import Foundation

/// A line of timed lyrics: the moment that it starts, and its words, empty for a break between verses. The TV app
/// gets the lines from the iPhone in this form.
struct LyricLine: Hashable, Codable, Sendable {
    var time: TimeInterval
    var text: String
}
