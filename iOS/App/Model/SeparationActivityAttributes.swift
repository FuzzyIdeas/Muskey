import ActivityKit
import Foundation

/// The Live Activity of the accurate separation that the iPhone asked a paired Mac for: the song, the Mac, how far it
/// got and the time left, with Stop, and Resume while it is paused. Compiled into the app and the MuskeyLive extension.
struct SeparationActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Step: String, Codable, Hashable {
            /// `model`: the Mac downloads the separation model first.
            case sending, model, separating, waiting, paused, downloading, done, failed
        }

        var step: Step
        /// From 0 to 1, as the app knew it at `checked`.
        var progress: Double
        /// While the Mac separates and knows the time left: the moment that the bar started from and the moment that
        /// the Mac expects to finish, so the bar and the time left move on while the app is suspended.
        var from: Date?
        var until: Date?
        /// The Mac's name.
        var mac: String
        /// When the app last heard from the Mac.
        var checked: Date

        /// The bar runs on its own toward `until`.
        var runs: Bool { step == .separating && from != nil && until != nil }

        /// The status line under the song's title, without the time left, which a running bar shows as a timer.
        var line: String {
            let percent = "\(Int((progress * 100).rounded(.down)))%"
            return switch step {
            case .sending: "Sending to \(mac) · \(percent)"
            case .model: "Downloading the model on \(mac) · \(percent)"
            case .separating: runs ? "Separating on \(mac)" : "Separating on \(mac) · \(percent)"
            case .waiting: "Waiting on \(mac) · \(percent)"
            case .paused: "Separation paused at \(percent)"
            case .downloading: "Downloading 12 instruments · \(percent)"
            case .done: "Separation done"
            case .failed: "Separation failed"
            }
        }
    }

    /// The song's title.
    var title: String
}
