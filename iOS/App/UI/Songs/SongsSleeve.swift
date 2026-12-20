import SwiftUI

// The record sleeve and its size, which the grid, the vinyl cabinet and the Apple TV's library share.

/// The size of the sleeves: as many columns as fit, at least three, and each sleeve as wide as its column allows once
/// the room for the record beside it is left.
struct SongsSleeveLayout {
    let columns: Int
    let tile: CGFloat
    let sleeve: CGFloat

    static let gutter: CGFloat = 10
    static let smallestTile: CGFloat = 112
    /// The share of a sleeve's width that the record shows beside it, resting and pulled out.
    static let restingPeek: CGFloat = 0.08
    static let pulledPeek: CGFloat = 0.18

    /// `width` is the width of a row of the list, the same as its cards, or 0 before a row measured it.
    init(width: CGFloat) {
        let room = width > 0 ? width : 3 * Self.smallestTile + 2 * Self.gutter
        columns = max(3, Int((room + Self.gutter) / (Self.smallestTile + Self.gutter)))
        tile = (room - Self.gutter * CGFloat(columns - 1)) / CGFloat(columns)
        sleeve = tile / (1 + Self.pulledPeek)
    }
}

/// A record sleeve: the cover printed on thin card, with a paper edge and a soft shadow. The shadow is a picture
/// blurred once (SleeveFlowShadow): a live shadow has no outline that Core Animation knows, so it was drawn offscreen
/// again on every frame that the grid scrolled, once for each sleeve on screen.
struct SongsSleeve: View {
    let song: Song?
    let side: CGFloat
    let open: Bool
    var shadow = true
    var radius = Self.radius
    /// The styles of the riffle's sleeves. The grid's sleeves stay clean.
    var wear: SleeveWear?

    static let radius: CGFloat = 3
    /// How much a song or a sleeve shows while it waits for a Mac that doesn't answer.
    static let waitingOpacity = 0.4

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        SongsCover(song: song, size: side, radius: radius, wear: wear)
            // Card under the cover, so a sleeve without a cover hides its record like the others.
            .background { shape.fill(Theme.card) }
            .overlay {
                // The light on printed card. A dark shade by the open side read as a smudge on pale covers.
                LinearGradient(stops: [.init(color: .white.opacity(0.1), location: 0), .init(color: .clear, location: 0.45)],
                               startPoint: .leading, endPoint: .trailing)
                    .clipShape(shape)
                    .allowsHitTesting(false)
            }
            .overlay { shape.strokeBorder(.white.opacity(0.22), lineWidth: 0.75) }
            .overlay { shape.strokeBorder(SongsPalette.honey, lineWidth: open ? 3 : 0) }
            .background {
                if shadow { SleeveFlowShadow(width: side, height: side, corner: radius, blur: side * 0.035, y: side * 0.025) }
            }
    }
}
