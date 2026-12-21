import SwiftUI

/// The title over the artist, centred, as the player face shows them under the record on the iPhone, the iPad and the
/// TV, and in the iPhone's top row. A title or an artist too long for the width scrolls, so it can be read whole.
struct SongNames: View {
    let title: String
    let artist: String?
    let titleFont: Font
    let artistFont: Font
    /// Tighter letters for the large title under the record.
    var tracking: CGFloat = 0
    var spacing: CGFloat = 2
    var artistColour = Theme.muted.opacity(0.8)

    var body: some View {
        VStack(spacing: spacing) {
            Marquee {
                Text(title)
                    .font(titleFont)
                    .tracking(tracking)
                    .foregroundStyle(Theme.ink)
            }
            if let artist, !artist.isEmpty {
                Marquee {
                    Text(artist)
                        .font(artistFont)
                        .foregroundStyle(artistColour)
                }
            }
        }
        .lineLimit(1)
        .truncationMode(.tail)
        .multilineTextAlignment(.center)
    }
}
