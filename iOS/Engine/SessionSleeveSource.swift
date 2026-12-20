import Foundation

// The sleeve of a session album and what its drawing reads of the recording, which the Recordings box draws on the
// iPhone, the iPad and the Apple TV.

/// The sleeve of an album made of a long recording: one of the styles that Muskey draws, the version that Shuffle drew,
/// and the photo of the session that the Photo style shows.
struct SessionSleeve: Codable, Equatable, Sendable {
    enum Style: String, Codable, CaseIterable, Sendable {
        case stripes, dots, photo, date, lines, record, field
    }

    var style: Style
    var seed: Int
    /// The photo library's id of the photo on a Photo sleeve.
    var photo: String?

    /// The style that a new album gets: a photo of the session when there is one, otherwise one of the drawn styles,
    /// picked by the recording's id so that every session doesn't get the same sleeve.
    static func automatic(id: UUID, photos: [String]) -> SessionSleeve {
        if let first = photos.first { return SessionSleeve(style: .photo, seed: 0, photo: first) }
        let drawn = Style.allCases.filter { $0 != .photo }
        let pick = Int(id.uuid.0) % drawn.count
        return SessionSleeve(style: drawn[pick], seed: Int(id.uuid.1) % 3)
    }
}

/// What the sleeves draw of a long recording: its kinds and loudness over the whole length, and its parts.
struct SessionSleeveSource: Equatable, Sendable {
    struct Part: Equatable, Sendable {
        var range: ClosedRange<Double>
        var kind: SoundKind
    }

    var duration: Double
    /// The kind of each of `count` equal stretches of the recording.
    var kinds: [SoundKind]
    /// The loudness of each stretch, 0…1.
    var levels: [Float]
    var parts: [Part]
    var tracks: Int
    var date: Date

    static let count = 240

    /// The seconds of each kind, for the Colour field.
    var seconds: [SoundKind: Double] {
        parts.reduce(into: [:]) { $0[$1.kind, default: 0] += $1.range.upperBound - $1.range.lowerBound }
    }

    /// The kind and loudness of the stretch at a fraction of the recording.
    func at(_ fraction: Double) -> (kind: SoundKind, level: Float) {
        guard !kinds.isEmpty else { return (.silence, 0) }
        let i = min(kinds.count - 1, max(0, Int(fraction * Double(kinds.count))))
        return (kinds[i], i < levels.count ? levels[i] : 0)
    }
}

extension SessionSleeveSource {
    /// The date as the back of the sleeve and the Date style write it: "14 December 2026".
    static func longDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.setLocalizedDateFormatFromTemplate("d MMMM yyyy")
        return formatter.string(from: date)
    }
}
