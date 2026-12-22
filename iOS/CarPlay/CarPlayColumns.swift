import UIKit

/// How many tiles CarPlay shows on a line of a grid. It fits as many as the width of the list takes, from three to
/// seven, and doesn't tell the app how many, so the number is worked out from the car's screen, unless Settings has it.
@MainActor
enum CarPlayColumns {
    /// The numbers that Settings offers.
    static let choices = 3 ... 7

    /// The tiles on a line of a list that is `width` points wide.
    static func count(listWidth width: CGFloat) -> Int {
        switch width {
        case ..<284: 3
        case ..<382: 4
        case ..<460: 5
        case ..<538: 6
        default: 7
        }
    }

    /// The tiles on a line of a car screen, less CarPlay's own bar at its side and the margins of the list. A width that
    /// isn't known counts as six, whose rows also fill lines of three and four.
    static func estimate(screenWidth: CGFloat?) -> Int {
        guard let screenWidth, screenWidth > 0 else { return 6 }
        return count(listWidth: screenWidth - sideBar - 2 * margin)
    }

    /// The most tiles, up to `limit`, that fill whole lines.
    static func tilesPerRow(columns: Int, limit: Int) -> Int {
        let columns = max(1, columns)
        return max(columns, limit / columns * columns)
    }

    private static let sideBar: CGFloat = 60
    private static let margin: CGFloat = 16

    static var screenWidth: CGFloat? {
        UIScreen.screens.first { $0.traitCollection.userInterfaceIdiom == .carPlay }?.bounds.width
    }
}
