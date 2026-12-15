import Foundation

/// Pauses a recording after ten minutes in which the microphone heard only silence, the way Pause does, so nothing that
/// was recorded is lost. The minutes are counted on a steady clock and not on the playhead, which goes back to the
/// start of a loop.
struct SilenceStop: Equatable {
    /// Ten minutes, or the seconds of `--studio-silence-stop=<seconds>`, for tests.
    static let standard: TimeInterval = {
        let flag = "--studio-silence-stop="
        if let argument = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix(flag) }),
           let seconds = TimeInterval(argument.dropFirst(flag.count)), seconds > 0 {
            return seconds
        }
        return 600
    }()

    var limit = Self.standard
    /// When the silence started, on the clock of `heard(_:at:)`. Nil while something else is heard.
    private(set) var since: TimeInterval?

    /// Notes the kind heard at `now`, in seconds of a steady clock. Returns true once only silence was heard for `limit`.
    /// Anything else, or nothing sorted yet, starts the count over.
    mutating func heard(_ kind: SoundKind?, at now: TimeInterval) -> Bool {
        guard kind == .silence else {
            since = nil
            return false
        }
        let start = since ?? now
        since = start
        return now - start >= limit
    }

    /// Starts the count over, when a recording starts or stops.
    mutating func reset() { since = nil }
}
