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

    /// `columns` sleeves across `width`, `gutter` apart, as the Apple TV's grid lays them out.
    init(width: CGFloat, columns: Int, gutter: CGFloat) {
        self.columns = columns
        tile = (width - gutter * CGFloat(columns - 1)) / CGFloat(columns)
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

/// An album in the grid as a record in its sleeve, with its title and artist under it: the cover printed on the sleeve
/// and the record showing at its open side, further out while it is `pulled`. The iPhone's and iPad's grid
/// (SongsSleeveTile) and the Apple TV's grid show it.
struct SongsSleeveTileFace: View {
    let album: Album
    let layout: SongsSleeveLayout
    let subtitle: String
    /// The sleeve's mouth shows open, as for the album whose songs show under its row.
    let open: Bool
    let pulled: Bool
    let spinning: Bool
    var titleFont = Theme.font(13, .semibold)
    var subtitleFont = Theme.font(12, .medium)
    var textGap: CGFloat = 6
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let side = layout.sleeve
        let record = side * 0.92
        let peek = pulled ? SongsSleeveLayout.pulledPeek : SongsSleeveLayout.restingPeek
        VStack(alignment: .leading, spacing: 2) {
            ZStack(alignment: .leading) {
                SongsRecord(song: album.coverSong, size: record, spinning: spinning)
                    .offset(x: side * (1 + peek) - record)
                    .animation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.2), value: peek)
                SongsSleeve(song: album.coverSong, side: side, open: open)
            }
            .frame(width: layout.tile, height: side, alignment: .leading)
            .padding(.bottom, textGap)
            Text(album.title)
                .font(titleFont)
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
            Text(subtitle)
                .font(subtitleFont)
                .foregroundStyle(Theme.muted.opacity(0.8))
                .lineLimit(1)
        }
    }
}
