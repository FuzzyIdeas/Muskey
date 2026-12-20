import UIKit

/// Haptic ticks: each semitone of the ring, each 1% of tempo, the flip of the page and the snap of a loop's ends. The
/// Apple TV has no haptics, so they do nothing there.
@MainActor
enum Haptics {
    #if os(tvOS)
        static func tick() {}
        static func tap() {}
        static func flip() {}
        static func warning() {}
        static func success() {}
    #else
        private static let selection = UISelectionFeedbackGenerator()
        private static let light = UIImpactFeedbackGenerator(style: .light)
        private static let medium = UIImpactFeedbackGenerator(style: .medium)
        private static let notification = UINotificationFeedbackGenerator()

        static func tick() { selection.selectionChanged() }
        static func tap() { light.impactOccurred() }
        static func flip() { medium.impactOccurred() }
        /// Something that was asked for didn't happen: a list with nothing to shuffle, an order that wasn't saved.
        static func warning() { notification.notificationOccurred(.warning) }
        /// Something slow that was asked for is done: the library was deleted.
        static func success() { notification.notificationOccurred(.success) }
    #endif
}
