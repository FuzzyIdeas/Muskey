import ActivityKit
import Foundation

/// The Live Activity of an album that a paired Mac adds for this iPhone (Add Album of a pasted link): the album, the
/// Mac and how many songs are done, on the Lock Screen and in the Dynamic Island. An add on the iPhone has none, since
/// iOS shows the progress of its background task itself. Compiled into the app and the MuskeyLive extension.
struct AlbumActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Step: String, Codable, Hashable {
            case adding, stopped, failed, added
        }

        var step: Step
        /// The line under the album's name, as the songs face's pill writes it: `Adding on Studio · 3 of 12`.
        var line: String
        var completed: Int
        var total: Int
        /// From 0 to 1, nil before the songs are known.
        var progress: Double?
        /// When the app last heard from the Mac.
        var checked: Date
    }

    /// The album's name.
    var title: String
}
